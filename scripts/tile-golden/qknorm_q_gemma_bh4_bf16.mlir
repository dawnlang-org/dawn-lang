cuda_tile.module @m {
  entry @qknorm_q_gemma_bh4_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<f32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<i32>>, %arg4: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %2 = make_tensor_view %1, shape = [7, 10, 64], strides = [640, 64, 1] : tensor_view<7x10x64xbf16, strides=[640, 64, 1]>
    %3 = make_partition_view %2 : partition_view<tile=(1x4x64), padding_value = zero, tensor_view<7x10x64xbf16, strides=[640, 64, 1]>, dim_map=[0, 1, 2]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8, %9 = get_tile_block_id : tile<i32>
    %10, %11, %12 = get_tile_block_id : tile<i32>
    %13, %14 = load_view_tko weak %3[%4, %8, %12] token=%0 : partition_view<tile=(1x4x64), padding_value = zero, tensor_view<7x10x64xbf16, strides=[640, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x4x64xbf16>, token
    %15 = reshape %13 : tile<1x4x64xbf16> -> tile<4x64xbf16>
    %16 = ftof %15 rounding<nearest_even> : tile<4x64xbf16> -> tile<4x64xf32>
    %17 = constant <i32: 0> : tile<i32>
    %18 = assume div_by<16>, %arg1 : tile<ptr<f32>>
    %19 = offset %18, %17 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %20 = make_tensor_view %19, shape = [1, 64], strides = [64, 1] : tensor_view<1x64xf32, strides=[64, 1]>
    %21 = make_partition_view %20 : partition_view<tile=(1x64), padding_value = zero, tensor_view<1x64xf32, strides=[64, 1]>, dim_map=[0, 1]>
    %22, %23 = load_view_tko weak %21[%17, %17] token=%0 : partition_view<tile=(1x64), padding_value = zero, tensor_view<1x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x64xf32>, token
    %24 = assume div_by<16>, %arg3 : tile<ptr<i32>>
    %25 = make_tensor_view %24, shape = [7], strides = [1] : tensor_view<7xi32, strides=[1]>
    %26 = make_partition_view %25 : partition_view<tile=(1), padding_value = zero, tensor_view<7xi32, strides=[1]>, dim_map=[0]>
    %27, %28 = load_view_tko weak %26[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<7xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
    %29 = reshape %27 : tile<1xi32> -> tile<i32>
    %30 = constant <i32: 63> : tile<i32>
    %31 = mini %29, %30 signed : tile<i32>
    %32 = constant <i32: 0> : tile<i32>
    %33 = maxi %32, %31 signed : tile<i32>
    %34 = constant <i32: 0> : tile<i32>
    %35 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %36 = offset %35, %34 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %37 = make_tensor_view %36, shape = [64, 64], strides = [64, 1] : tensor_view<64x64xf32, strides=[64, 1]>
    %38 = make_partition_view %37 : partition_view<tile=(1x32), padding_value = zero, tensor_view<64x64xf32, strides=[64, 1]>, dim_map=[0, 1]>
    %39, %40 = load_view_tko weak %38[%33, %34] token=%0 : partition_view<tile=(1x32), padding_value = zero, tensor_view<64x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x32xf32>, token
    %41 = constant <i32: 1> : tile<i32>
    %42, %43 = load_view_tko weak %38[%33, %41] token=%0 : partition_view<tile=(1x32), padding_value = zero, tensor_view<64x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x32xf32>, token
    %44 = mulf %16, %16 rounding<nearest_even> : tile<4x64xf32>
    %45 = reduce %44 dim=1 identities=[0.0 : f32] : tile<4x64xf32> -> tile<4xf32> (%46: tile<f32>, %47: tile<f32>) {
      %48 = addf %46, %47 rounding<nearest_even> : tile<f32>
      yield %48 : tile<f32>
    }
    %49 = reshape %45 : tile<4xf32> -> tile<4x1xf32>
    %50 = constant <f32: 0.015625> : tile<4x1xf32>
    %51 = mulf %49, %50 rounding<nearest_even> : tile<4x1xf32>
    %52 = constant <f32: 9.999999974752427E-7> : tile<4x1xf32>
    %53 = addf %51, %52 rounding<nearest_even> : tile<4x1xf32>
    %54 = rsqrt %53 : tile<4x1xf32>
    %55 = constant <f32: 1.0> : tile<1x64xf32>
    %56 = addf %22, %55 rounding<nearest_even> : tile<1x64xf32>
    %57 = broadcast %56 : tile<1x64xf32> -> tile<4x64xf32>
    %58 = broadcast %54 : tile<4x1xf32> -> tile<4x64xf32>
    %59 = mulf %16, %58 rounding<nearest_even> : tile<4x64xf32>
    %60 = mulf %59, %57 rounding<nearest_even> : tile<4x64xf32>
    %61 = constant <i32: 0> : tile<i32>
    %62 = broadcast %39 : tile<1x32xf32> -> tile<4x32xf32>
    %63 = broadcast %42 : tile<1x32xf32> -> tile<4x32xf32>
    %64 = extract %60[%61, %61] : tile<4x64xf32> -> tile<4x32xf32>
    %65 = constant <i32: 1> : tile<i32>
    %66 = extract %60[%61, %65] : tile<4x64xf32> -> tile<4x32xf32>
    %67 = mulf %64, %62 rounding<nearest_even> : tile<4x32xf32>
    %68 = mulf %66, %63 rounding<nearest_even> : tile<4x32xf32>
    %69 = subf %67, %68 rounding<nearest_even> : tile<4x32xf32>
    %70 = mulf %66, %62 rounding<nearest_even> : tile<4x32xf32>
    %71 = mulf %64, %63 rounding<nearest_even> : tile<4x32xf32>
    %72 = addf %70, %71 rounding<nearest_even> : tile<4x32xf32>
    %73 = cat %69, %72 dim = 1 : tile<4x32xf32>, tile<4x32xf32> -> tile<4x64xf32>
    %74 = ftof %73 rounding<nearest_even> : tile<4x64xf32> -> tile<4x64xbf16>
    %75 = reshape %74 : tile<4x64xbf16> -> tile<1x4x64xbf16>
    %76 = assume div_by<16>, %arg4 : tile<ptr<bf16>>
    %77 = make_tensor_view %76, shape = [7, 10, 64], strides = [640, 64, 1] : tensor_view<7x10x64xbf16, strides=[640, 64, 1]>
    %78 = make_partition_view %77 : partition_view<tile=(1x4x64), padding_value = zero, tensor_view<7x10x64xbf16, strides=[640, 64, 1]>, dim_map=[0, 1, 2]>
    %79 = store_view_tko weak %75, %78[%4, %8, %12] token=%0 : tile<1x4x64xbf16>, partition_view<tile=(1x4x64), padding_value = zero, tensor_view<7x10x64xbf16, strides=[640, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
