cuda_tile.module @m {
  entry @ssd_pass_n64_f32(%arg0: tile<ptr<f32>>, %arg1: tile<ptr<f32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<f32>>, %arg4: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2, %3, %4 = get_tile_block_id : tile<i32>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8, %9, %10 = get_tile_block_id : tile<i32>
    %11 = assume div_by<16>, %arg0 : tile<ptr<f32>>
    %12 = offset %11, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %13 = make_tensor_view %12, shape = [4096, 64], strides = [64, 1] : tensor_view<4096x64xf32, strides=[64, 1]>
    %14 = make_partition_view %13 : partition_view<tile=(32x32), padding_value = zero, tensor_view<4096x64xf32, strides=[64, 1]>, dim_map=[0, 1]>
    %15 = assume div_by<16>, %arg3 : tile<ptr<f32>>
    %16 = offset %15, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %17 = make_tensor_view %16, shape = [4096, 64], strides = [64, 1] : tensor_view<4096x64xf32, strides=[64, 1]>
    %18 = make_partition_view %17 : partition_view<tile=(32x32), tensor_view<4096x64xf32, strides=[64, 1]>, dim_map=[0, 1]>
    %19 = assume div_by<16>, %arg1 : tile<ptr<f32>>
    %20 = offset %19, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %21 = make_tensor_view %20, shape = [64, 64], strides = [64, 1] : tensor_view<64x64xf32, strides=[64, 1]>
    %22 = make_partition_view %21 : partition_view<tile=(1x1), padding_value = zero, tensor_view<64x64xf32, strides=[64, 1]>, dim_map=[0, 1]>
    %23 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %24 = offset %23, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %25 = make_tensor_view %24, shape = [1024, 64], strides = [64, 1] : tensor_view<1024x64xf32, strides=[64, 1]>
    %26 = make_partition_view %25 : partition_view<tile=(32x32), padding_value = zero, tensor_view<1024x64xf32, strides=[64, 1]>, dim_map=[0, 1]>
    %27 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %28 = offset %27, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %29 = make_tensor_view %28, shape = [1024, 64], strides = [64, 1] : tensor_view<1024x64xf32, strides=[64, 1]>
    %30 = make_partition_view %29 : partition_view<tile=(32x32), tensor_view<1024x64xf32, strides=[64, 1]>, dim_map=[0, 1]>
    %31 = constant <i32: 2> : tile<i32>
    %32 = muli %2, %31 : tile<i32>
    %33 = addi %32, %6 : tile<i32>
    %34, %35 = load_view_tko weak %26[%33, %10] token=%0 : partition_view<tile=(32x32), padding_value = zero, tensor_view<1024x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x32xf32>, token
    %36 = constant <i32: 63> : tile<i32>
    %37 = constant <i32: 4> : tile<i32>
    %38 = constant <i32: 1> : tile<i32>
    %39, %40 = for %41 in (%1 to %37, step %38) : tile<i32> iter_values(%42 = %34, %43 = %0) -> (tile<32x32xf32>, token) {
      %44 = constant <i32: 4> : tile<i32>
      %45 = muli %2, %44 : tile<i32>
      %46 = addi %45, %41 : tile<i32>
      %47 = constant <i32: 2> : tile<i32>
      %48 = muli %46, %47 : tile<i32>
      %49 = addi %48, %6 : tile<i32>
      %50, %51 = load_view_tko weak %22[%46, %36] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<64x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xf32>, token
      %52 = broadcast %50 : tile<1x1xf32> -> tile<32x32xf32>
      %53 = exp %52 : tile<32x32xf32>
      %54, %55 = load_view_tko weak %14[%49, %10] token=%0 : partition_view<tile=(32x32), padding_value = zero, tensor_view<4096x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x32xf32>, token
      %56 = mulf %42, %53 rounding<nearest_even> : tile<32x32xf32>
      %57 = addf %56, %54 rounding<nearest_even> : tile<32x32xf32>
      %58 = store_view_tko weak %42, %18[%49, %10] token=%43 : tile<32x32xf32>, partition_view<tile=(32x32), tensor_view<4096x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> token
      continue %57, %58 : tile<32x32xf32>, token
    }
    %59 = store_view_tko weak %39, %30[%33, %10] token=%40 : tile<32x32xf32>, partition_view<tile=(32x32), tensor_view<1024x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
