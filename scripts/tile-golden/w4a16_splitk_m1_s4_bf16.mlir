cuda_tile.module @m {
  entry @w4a16_splitk_m1_s4_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<i32>>, %arg2: tile<ptr<bf16>>, %arg3: tile<ptr<bf16>>, %arg4: tile<ptr<f32>>) {
    %0 = make_token : token
    %1, %2, %3 = get_tile_block_id : tile<i32>
    %4 = constant <i32: 8> : tile<i32>
    %5 = muli %1, %4 : tile<i32>
    %6 = constant <i32: 32> : tile<i32>
    %7 = mini %5, %6 signed : tile<i32>
    %8 = constant <i32: 8> : tile<i32>
    %9 = addi %7, %8 : tile<i32>
    %10 = constant <i32: 32> : tile<i32>
    %11 = mini %9, %10 signed : tile<i32>
    %12 = iota : tile<8xi32>
    %13 = constant <i32: 4> : tile<8xi32>
    %14 = muli %12, %13 : tile<8xi32>
    %15 = reshape %14 : tile<8xi32> -> tile<1x1x8xi32>
    %16 = constant <f32: 0.0> : tile<16x64xf32>
    %17 = constant <i32: 1> : tile<i32>
    %18 = for %19 in (%7 to %11, step %17) : tile<i32> iter_values(%20 = %16) -> (tile<16x64xf32>) {
      %21 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
      %22 = make_tensor_view %21, shape = [1, 1024], strides = [1024, 1] : tensor_view<1x1024xbf16, strides=[1024, 1]>
      %23 = make_partition_view %22 : partition_view<tile=(16x32), padding_value = zero, tensor_view<1x1024xbf16, strides=[1024, 1]>, dim_map=[0, 1]>
      %24, %25, %26 = get_tile_block_id : tile<i32>
      %27, %28 = load_view_tko weak %23[%25, %19] token=%0 : partition_view<tile=(16x32), padding_value = zero, tensor_view<1x1024xbf16, strides=[1024, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<16x32xbf16>, token
      %29 = assume div_by<16>, %arg1 : tile<ptr<i32>>
      %30 = make_tensor_view %29, shape = [1024, 32], strides = [32, 1] : tensor_view<1024x32xi32, strides=[32, 1]>
      %31 = make_partition_view %30 : partition_view<tile=(32x8), padding_value = zero, tensor_view<1024x32xi32, strides=[32, 1]>, dim_map=[0, 1]>
      %32, %33, %34 = get_tile_block_id : tile<i32>
      %35, %36 = load_view_tko weak %31[%19, %34] token=%0 : partition_view<tile=(32x8), padding_value = zero, tensor_view<1024x32xi32, strides=[32, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x8xi32>, token
      %37 = reshape %35 : tile<32x8xi32> -> tile<32x8x1xi32>
      %38 = broadcast %37 : tile<32x8x1xi32> -> tile<32x8x8xi32>
      %39 = constant <i32: 31> : tile<1x1x8xi32>
      %40 = andi %15, %39 : tile<1x1x8xi32>
      %41 = broadcast %40 : tile<1x1x8xi32> -> tile<32x8x8xi32>
      %42 = shri %38, %41 unsigned : tile<32x8x8xi32>
      %43 = constant <i32: 15> : tile<32x8x8xi32>
      %44 = andi %42, %43 : tile<32x8x8xi32>
      %45 = reshape %44 : tile<32x8x8xi32> -> tile<32x64xi32>
      %46 = itof %45 signed rounding<nearest_even> : tile<32x64xi32> -> tile<32x64xf32>
      %47 = constant <i32: 4> : tile<i32>
      %48 = divi %19, %47 signed : tile<i32>
      %49 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
      %50 = make_tensor_view %49, shape = [8, 256], strides = [256, 1] : tensor_view<8x256xbf16, strides=[256, 1]>
      %51 = make_partition_view %50 : partition_view<tile=(1x64), padding_value = zero, tensor_view<8x256xbf16, strides=[256, 1]>, dim_map=[0, 1]>
      %52, %53 = load_view_tko weak %51[%48, %34] token=%0 : partition_view<tile=(1x64), padding_value = zero, tensor_view<8x256xbf16, strides=[256, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x64xbf16>, token
      %54 = ftof %52 rounding<nearest_even> : tile<1x64xbf16> -> tile<1x64xf32>
      %55 = broadcast %54 : tile<1x64xf32> -> tile<32x64xf32>
      %56 = assume div_by<16>, %arg3 : tile<ptr<bf16>>
      %57 = make_tensor_view %56, shape = [8, 256], strides = [256, 1] : tensor_view<8x256xbf16, strides=[256, 1]>
      %58 = make_partition_view %57 : partition_view<tile=(1x64), padding_value = zero, tensor_view<8x256xbf16, strides=[256, 1]>, dim_map=[0, 1]>
      %59, %60 = load_view_tko weak %58[%48, %34] token=%0 : partition_view<tile=(1x64), padding_value = zero, tensor_view<8x256xbf16, strides=[256, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x64xbf16>, token
      %61 = ftof %59 rounding<nearest_even> : tile<1x64xbf16> -> tile<1x64xf32>
      %62 = broadcast %61 : tile<1x64xf32> -> tile<32x64xf32>
      %63 = subf %46, %62 rounding<nearest_even> : tile<32x64xf32>
      %64 = mulf %63, %55 rounding<nearest_even> : tile<32x64xf32>
      %65 = ftof %64 rounding<nearest_even> : tile<32x64xf32> -> tile<32x64xbf16>
      %66 = mmaf %27, %65, %20 : tile<16x32xbf16>, tile<32x64xbf16>, tile<16x64xf32>
      continue %66 : tile<16x64xf32>
    }
    %67 = reshape %18 : tile<16x64xf32> -> tile<1x16x64xf32>
    %68 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %69 = make_tensor_view %68, shape = [4, 1, 256], strides = [256, 256, 1] : tensor_view<4x1x256xf32, strides=[256, 256, 1]>
    %70 = make_partition_view %69 : partition_view<tile=(1x16x64), padding_value = zero, tensor_view<4x1x256xf32, strides=[256, 256, 1]>, dim_map=[0, 1, 2]>
    %71, %72, %73 = get_tile_block_id : tile<i32>
    %74, %75, %76 = get_tile_block_id : tile<i32>
    %77, %78, %79 = get_tile_block_id : tile<i32>
    %80 = store_view_tko weak %67, %70[%71, %75, %79] token=%0 : tile<1x16x64xf32>, partition_view<tile=(1x16x64), padding_value = zero, tensor_view<4x1x256xf32, strides=[256, 256, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
